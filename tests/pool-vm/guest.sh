#!/bin/bash
# shellcheck disable=SC2034  # settings read by donkeybox.sh functions
# PID 1 of the disk-layout test VM (tests/pool-vm/run.sh). This machine's root is a read-only 9p share; /etc gets a
# writable overlay, the rest tmpfs, so DonkeyBox's functions run as on the laptop. /dev/vda is the blank target disk.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
R=/home/user/donkeybox
mkdir -p /mnt/out 2>/dev/null; mount -t tmpfs tmpfs /mnt; mkdir -p /mnt/out
mount -t 9p -o trans=virtio,version=9p2000.L out /mnt/out
exec >/mnt/out/guest.log 2>&1
for d in /tmp /run /var/lib /var/log /var/tmp /srv /boot; do mount -t tmpfs tmpfs "$d"; done
mkdir -p /dev/pts /dev/shm; mount -t devpts devpts /dev/pts; mount -t tmpfs tmpfs /dev/shm
ln -sf /proc/self/fd /dev/fd
kdir=$(sed -n 's/.*dbx_kdir=\([^ ]*\).*/\1/p' /proc/cmdline)
for m in overlay dm_crypt exfat; do modprobe -d "$kdir" "$m" || echo "modprobe $m failed"; done
for d in /etc /usr/local /opt /root; do   # writable copies of the read-only share
  mkdir -p "/run/ov$d/u" "/run/ov$d/w"; mount -t overlay overlay -o "lowerdir=$d,upperdir=/run/ov$d/u,workdir=/run/ov$d/w" "$d"
done
: >/etc/crypttab; : >/etc/fstab
/usr/lib/systemd/systemd-udevd --daemon 2>/dev/null || /lib/systemd/systemd-udevd --daemon
udevadm trigger; udevadm settle -t 20

RES=/mnt/out/result.log; fails=0
check() { if eval "$2"; then echo "PASS $1" | tee -a "$RES"; else echo "FAIL $1" | tee -a "$RES"; fails=$((fails + 1)); fi; }
step() { echo "== $* ($(date +%T))" | tee -a "$RES"; }
finish() { sync; if ((fails == 0)); then echo "ALL PASSED" >>"$RES"; else echo "$fails FAILED" >>"$RES"; fi; sync; poweroff -f; }

export DONKEYBOX_LIB=1 TEST_MODE=yes TEST_PASSWORD=PoolVm2027 TEST_DISK=/dev/vda WINDOW=no MENU=no
export ENABLE_WINDOWS=yes ENABLE_MACOS=yes ENABLE_AI=no ENABLE_CLAUDE=no SUDO_USER=beast
# shellcheck source=../../scripts/donkeybox.sh
source "$R/scripts/donkeybox.sh" || { echo "FAIL couldn't load donkeybox.sh" >>"$RES"; finish; }
set +eu; trap - ERR EXIT
systemd-detect-virt() { echo kvm; }   # no whole-disk TRIM of the virtual disk (real hardware only)
systemctl() { echo "(systemctl $* skipped: no systemd in the test VM)"; return 0; }
LIVE_USER=beast LOG_FILE=/var/log/donkeybox.log MIN_DISK_GIB=400
SIZES=auto SZ_WIN=64 SZ_MAC=64 SZ_SHARED=16 SIZE_SCREEN=no

step "live session: plan, partition, staging"
p_partition; rc=$?
check "p_partition: done (rc $rc)" '((rc == 0))'
check "  7 partitions: esp boot launcher-a launcher-b ubuntu pool staging" \
  '[[ $(lsblk -rno PARTLABEL /dev/vda | grep -c donkeybox-) == 7 && -e $(bylabel donkeybox-pool) && ! -e $(bylabel donkeybox-win) ]]'
check "  pool partition = 64 + 64 + 16 + 2 GiB" '(( $(lsblk -bdno SIZE "$(bylabel donkeybox-pool)") == 146 * 1024**3 ))'
mount_staging && sizes_save
check "  sizes kept on staging for the installed stage" 'grep -qx "SZ_SHARED=16" "$STATE_DIR/sizes.conf"'

step "installed stage: pool, shared volume, VM volumes"
SZ_WIN=1 SZ_MAC=1 SZ_SHARED=1; sizes_load
check "sizes_load: the live session's sizes come back" '(( SZ_WIN == 64 && SZ_MAC == 64 && SZ_SHARED == 16 ))'
( p_pool ); rc=$?
vg=$(pool_vg)
check "p_pool: LVM group dbx_ + 8 hex digits (rc $rc)" '((rc == 0)) && [[ $vg =~ ^dbx_[0-9a-f]{8}$ ]]'
check "  win 64G, mac 64G, shared 16G" '[[ $(lvs --noheadings -o lv_name,lv_size --units g --nosuffix "$vg" | awk "{printf \"%s=%d \", \$1, \$2}") == "mac=64 shared=16 win=64 " ]]'
( p_shared ); rc=$?
check "p_shared: done (rc $rc)" '((rc == 0))'
check "  LUKS2 on the shared volume, key root-only" 'cryptsetup isLuks --type luks2 "$(vmvol shared)" && [[ $(stat -c %a "$KEYS/shared.key") == 400 ]]'
check "  inside: GPT, one exFAT partition labelled SHARED" \
  '[[ $(blkid -p -s PTTYPE -o value /dev/mapper/donkeybox-shared) == gpt ]] && lo=$(losetup -P -f --show /dev/mapper/donkeybox-shared) && udevadm settle && [[ $(blkid -s LABEL -o value ${lo}p1) == SHARED ]]; losetup -d "$lo" 2>/dev/null; true'
check "  crypttab opens it at boot" 'grep -q "^donkeybox-shared UUID=$(blkid -s UUID -o value "$(vmvol shared)") $KEYS/shared.key luks,discard$" /etc/crypttab'
/usr/local/sbin/donkeybox-shared-mount start; rc=$?
check "donkeybox-shared-mount: /srv/shared mounted (rc $rc)" '((rc == 0)) && mountpoint -q /srv/shared'
echo "hello from Ubuntu" >/srv/shared/note.txt; sync
check "  a file written there reads back" '[[ $(cat /srv/shared/note.txt) == "hello from Ubuntu" ]]'
eval "$(sed -n '/^SHARED=/p; /^shared_free() {/p' "$R/scripts/vm/run-windows.sh")"
check "run-windows.sh: shared volume NOT handed over while Ubuntu has it" '! shared_free'
( make_volume win 1 ); rc1=$?; ( make_volume mac 2 ); rc2=$?
check "make_volume win + mac: done (rc $rc1 $rc2)" '((rc1 == 0 && rc2 == 0))'
check "  each is LUKS2 on its own logical volume, vg_win/vg_mac inside" \
  'cryptsetup isLuks "/dev/$vg/win" && cryptsetup isLuks "/dev/$vg/mac" && lvs vg_win/disk >/dev/null && lvs vg_mac/state >/dev/null'
check "  the shared key is on both guests' own volumes (root-only)" \
  'cmp -s "$KEYS/shared.key" "$VM_DIR/win/shared.key" && cmp -s "$KEYS/shared.key" "$VM_DIR/mac/shared.key" && [[ $(stat -c %a "$VM_DIR/win/shared.key") == 400 ]]'
check "  crypttab: win, mac, shared" '[[ $(grep -c "^donkeybox-\(win\|mac\|shared\) UUID=" /etc/crypttab) == 3 ]]'

step "a resumed run changes nothing"
( p_pool && p_shared && make_volume win 1 && make_volume mac 2 ) >/dev/null 2>&1; rc=$?
check "p_pool, p_shared, make_volume again: fine, the file is still there (rc $rc)" '((rc == 0)) && [[ $(cat /srv/shared/note.txt) == "hello from Ubuntu" ]]'

step "as the launcher sees it"
/usr/local/sbin/donkeybox-shared-mount stop; cryptsetup close donkeybox-shared
check "Ubuntu lets go: no mount, no loop device" '! mountpoint -q /srv/shared && [[ -z $(losetup -j /dev/mapper/donkeybox-shared -n 2>/dev/null) ]]'
eval "$(sed -n '/^part_on_disk() {/,/^}/p; /^vol() {/,/^}/p' "$R/scripts/launcher/donkeybox-launch")"
check "launcher vol win/mac/shared: the pool's logical volumes on its own disk" \
  '[[ $(vol win) == /dev/$vg/win && $(vol mac) == /dev/$vg/mac && $(vol shared) == /dev/$vg/shared ]]'
cryptsetup open --key-file "$VM_DIR/win/shared.key" "$(vol shared)" donkeybox-shared; rc=$?
check "  the shared volume opens with the key from the Windows volume, nothing typed (rc $rc)" '((rc == 0)) && [[ -b /dev/mapper/donkeybox-shared ]]'
check "run-windows.sh: now the shared volume IS handed over" 'shared_free'
cryptsetup close donkeybox-shared
mkfs.ext4 -q -F "$(bylabel donkeybox-boot)" && mount "$(bylabel donkeybox-boot)" /boot
eval "$(sed -n '/^vol_dev() {/,/^}/p' "$R/scripts/boot/donkeybox-secureboot")"
check "Secure Boot re-seal finds the VM volumes in the pool" '[[ $(vol_dev win) == /dev/$vg/win && $(vol_dev mac) == /dev/$vg/mac ]]'
check "vmvol (TPM enrolment) finds them too" '[[ $(vmvol win) == /dev/$vg/win && $(vmvol mac) == /dev/$vg/mac ]]'

step "cleanup: staging joins the pool"
LOG_FILE=/var/log/donkeybox.log; cp "$STATE_DIR/donkeybox.log" "$LOG_FILE" 2>/dev/null
umount "$STAGING" 2>/dev/null; sfdisk --no-reread --force --delete /dev/vda "$P_STAGING" >/dev/null 2>&1; partx -d --nr "$P_STAGING" /dev/vda
free0=$(vgs --noheadings -o vg_free --units g --nosuffix "$vg" | cut -d. -f1 | tr -d ' ')
( pool_grow /dev/vda ); rc=$?
free1=$(vgs --noheadings -o vg_free --units g --nosuffix "$vg" | cut -d. -f1 | tr -d ' ')
check "pool_grow: a donkeybox-pool2 partition joins the pool (rc $rc, free $free0 -> $free1 GiB)" \
  '((rc == 0)) && [[ -e $(bylabel donkeybox-pool2) ]] && (( free1 >= free0 + 127 ))'
lvextend -q -L +8G "$vg/shared" >/dev/null 2>&1; rc=$?
check "  room to change your mind: the shared volume grows by 8 GiB" '((rc == 0)) && (( $(lvs --noheadings -o lv_size --units g --nosuffix "$vg/shared" | cut -d. -f1) == 24 ))'
( pool_grow /dev/vda ); rc=$?
check "  pool_grow again: nothing to do (rc $rc)" '((rc == 0)) && [[ $(pvs --noheadings -o pv_name | grep -c vda) == 2 ]]'
finish
