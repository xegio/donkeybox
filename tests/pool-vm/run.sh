#!/usr/bin/env bash
# The disk layout (pool + encrypted shared volume, Dec 31) for real, in ONE standalone VM: DonkeyBox's own functions
# partition a blank 420 GiB virtual disk, make the pool, the shared volume and both VM volumes (LUKS2 + LVM), mount
# the shared volume, find everything the way the launcher and the Secure Boot re-seal do, hand the shared volume over
# only when Ubuntu lets go of it, and grow the pool with the freed staging space. No nested VM, no stick, no Ubuntu
# install: the VM boots an Ubuntu kernel and runs this machine's own tools from a read-only 9p share (guest.sh).
# What it can't show: the Ubuntu installer keeping the pool partition as is (the fake-stick run), a real guest
# mounting the shared drive (Windows/macOS: the rehearsal on the laptop).
#   bash tests/pool-vm/run.sh      (about 5-10 minutes. Needs qemu-system-x86, busybox-static, zstd, cpio, cryptsetup,
#                                   lvm2, exfatprogs, fdisk, parted, udev, kmod, and an Ubuntu kernel unpacked in $RIG/k
#                                   with linux-modules-extra too (exfat): see tests/nested/README.md. Run as root. The
#                                   repo must be at /home/user/donkeybox.)
set -uo pipefail
RIG=${RIG:-$HOME/rig}; OUT=$RIG/pool-out
KV=$(ls "$RIG/k/lib/modules" 2>/dev/null | head -1)
[[ -n $KV ]] || { echo "No unpacked Ubuntu kernel in $RIG/k (see tests/nested/README.md)"; exit 2; }
for t in qemu-system-x86_64 busybox zstd cpio cryptsetup lvm mkfs.exfat sfdisk partprobe udevadm modprobe; do
  command -v "$t" >/dev/null || { echo "missing: $t"; exit 2; }
done
grep -q "/exfat.ko" "$RIG/k/lib/modules/$KV/modules.dep" 2>/dev/null || depmod -b "$RIG/k" "$KV"
grep -q "/exfat.ko" "$RIG/k/lib/modules/$KV/modules.dep" || { echo "No exfat module in $RIG/k: unpack linux-modules-extra-$KV there too"; exit 2; }
K=$RIG/k/lib/modules/$KV
rm -rf "$OUT"; mkdir -p "$OUT"; chmod 777 "$OUT"

# Boot image: busybox + the 9p modules; it mounts this machine's file system read-only and runs guest.sh from it.
i=$(mktemp -d); mkdir -p "$i"/{bin,dev,proc,sys,newroot,mod}
cp "$(command -v busybox)" "$i/bin/"; for b in sh mount insmod switch_root mkdir sleep echo; do ln -s busybox "$i/bin/$b"; done
: >"$i/mod/load"
for m in netfs 9pnet 9pnet_virtio 9p; do
  for f in $(grep -E "/${m//_/[-_]}\.ko\.zst:" "$K/modules.dep" | sed 's/://' | tr ' ' '\n' | tac); do
    [[ -f $i/mod/$(basename "$f" .zst) ]] && continue
    zstd -q -d -f "$K/$f" -o "$i/mod/$(basename "$f" .zst)"; basename "$f" .zst >>"$i/mod/load"
  done
done
cat >"$i/init" <<'INIT'
#!/bin/sh
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
for m in $(cat /mod/load); do insmod /mod/$m; done
mount -t 9p -o trans=virtio,version=9p2000.L,ro,msize=1048576 root /newroot || { echo "POOL-VM: no 9p root"; sleep 5; exit 1; }
mount -t devtmpfs dev /newroot/dev; mount -t proc proc /newroot/proc; mount -t sysfs sys /newroot/sys
exec switch_root /newroot /bin/bash /home/user/donkeybox/tests/pool-vm/guest.sh
INIT
chmod +x "$i/init"; (cd "$i" && find . | cpio -o -H newc --quiet | gzip -1) >"$RIG/pool-init.img"; rm -rf "$i"

rm -f "$RIG/pool-disk.img"; truncate -s 420G "$RIG/pool-disk.img"   # sparse: only what is written takes space
echo "Booting the test VM (results stream below; full log: $OUT/guest.log)"
timeout 1800 qemu-system-x86_64 -machine q35,accel=tcg -cpu max -smp 2 -m 3072 -nodefaults -display none -no-reboot \
  -kernel "$RIG/k/boot/vmlinuz-$KV" -initrd "$RIG/pool-init.img" \
  -append "console=ttyS0 quiet loglevel=3 dbx_kdir=$RIG/k" \
  -virtfs local,path=/,mount_tag=root,security_model=none,readonly=on,multidevs=remap \
  -virtfs "local,path=$OUT,mount_tag=out,security_model=none" \
  -drive "if=none,id=d0,format=raw,file=$RIG/pool-disk.img,cache=unsafe,discard=unmap" -device virtio-blk-pci,drive=d0 \
  -serial "file:$OUT/console.log" &
qpid=$!
touch "$OUT/result.log"; tail -f "$OUT/result.log" --pid "$qpid" &
wait "$qpid"; sleep 1
rm -f "$RIG/pool-disk.img"
if grep -q '^ALL PASSED' "$OUT/result.log"; then exit 0; fi
echo "--- failed: last lines of the guest log ---"; tail -40 "$OUT/guest.log" 2>/dev/null || tail -40 "$OUT/console.log"
exit 1
