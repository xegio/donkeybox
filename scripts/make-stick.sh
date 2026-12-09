#!/usr/bin/env bash
# DonkeyBox stick maker for Linux: the same job as windows/donkeybox.ps1, from any Ubuntu/Debian machine,
# including a finished DonkeyBox laptop (to make your next one) or the DonkeyBox live session itself
# (a Tails-style clone).
#
#   One-liner:   curl -fsSL https://raw.githubusercontent.com/xegio/donkeybox/main/install.sh | bash
#   From a kit:  sudo ./scripts/make-stick.sh [path/to/dkong.zip]
#
# Builds a 16 GB FAT32 stick with the Ubuntu 24.04.x live system, the DonkeyBox kit and your ROM.
# STATUS: 0.1.0-alpha, UNTESTED on real sticks.
set -Eeuo pipefail
SELF=$(readlink -f "${BASH_SOURCE[0]}")
REPO=$(dirname "$(dirname "$SELF")")
export LOG_FILE=/tmp/donkeybox-stick.log
# shellcheck source=lib/ui.sh
source "$REPO/scripts/lib/ui.sh"
trap 'die "line $LINENO: $BASH_COMMAND"' ERR
[[ $EUID -eq 0 ]] || exec sudo -E "$SELF" "$@"
touch "$LOG_FILE"

RELEASE=https://releases.ubuntu.com/24.04
WORK=${DONKEYBOX_WORK:-/var/cache/donkeybox}      # internal disk, never the stick
STICK_GIB=16
mkdir -p "$WORK"
banner "DonkeyBox $(cat "$REPO/VERSION") - build a DonkeyBox stick (Linux)"

# ---- Donkey Kong is mandatory ----
ROM=${1:-}
if [[ -z $ROM && -f $REPO/roms/dkong.zip ]]; then ROM=$REPO/roms/dkong.zip; info "Using the ROM from this kit"; fi
if [[ -z $ROM ]] && command -v zenity >/dev/null && [[ -n ${SUDO_USER:-} ]]; then
  ROM=$(sudo -u "$SUDO_USER" env DISPLAY="${DISPLAY:-:0}" zenity --file-selection \
        --title='DonkeyBox: pick your Donkey Kong ROM (dkong.zip). Mandatory.' --file-filter='*.zip' 2>/dev/null || true)
fi
[[ -z $ROM ]] && read -r -p "Path to your dkong.zip: " ROM
[[ -f $ROM ]] || die "No ROM, no DonkeyBox. How to get one: https://github.com/xegio/donkeybox#getting-a-rom"
(( $(python3 -I -c 'import sys,zipfile;print(len(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ROM" 2>/dev/null || echo 0) >= 5 )) \
  || die "$ROM doesn't look like a Donkey Kong ROM set. No ROM, no DonkeyBox."
ROMDIR=$(dirname "$(readlink -f "$ROM")")
ok "ROM: $ROM"

# ---- Ubuntu ISO, verified ----
line=$(curl -fsSL "$RELEASE/SHA256SUMS" | grep -E 'ubuntu-24\.04[.0-9]*-desktop-amd64\.iso' | tail -1)
sha=${line%% *}; name=${line##*[ *]}
iso=$WORK/$name
info "Ubuntu: $name"
download "$RELEASE/$name" "$iso" "Download Ubuntu"
run_metered "Verify SHA256" 0 "echo 0" -- bash -c "echo '$sha  $iso' | sha256sum -c --quiet"

# ---- pick the stick ----
bootdisk=$(lsblk -no PKNAME "$(findmnt -no SOURCE /cdrom 2>/dev/null || findmnt -no SOURCE /)" 2>/dev/null | head -1 || true)
info "USB disks:"
lsblk -dpno NAME,SIZE,MODEL,TRAN | awk '$NF=="usb"' | sed 's/^/    /'
guess=$(lsblk -dpno NAME,TRAN | awk '$2=="usb"{print $1}' | grep -v "/$bootdisk\$" | head -1 || true)
read -r -p "Stick to ERASE [${guess:-none found}]: " dev; dev=${dev:-$guess}
[[ -b $dev ]] || die "$dev is not a disk"
[[ $(lsblk -dno TRAN "$dev") == usb ]] || die "$dev is not a USB disk. Refusing."
[[ $(basename "$dev") != "$bootdisk" ]] || die "$dev is the disk this system is running from. Plug in a second stick."
(( $(lsblk -bdno SIZE "$dev") >= STICK_GIB * 1024**3 )) || die "$dev is smaller than $STICK_GIB GB"
ask_exact "This ERASES $dev ($(lsblk -dno MODEL "$dev"), $(lsblk -dno SIZE "$dev"))." ERASE || die "Stopped. Nothing changed."

# ---- FAT32 stick with the ISO's files ----
for p in $(lsblk -lnpo NAME "$dev" | tail -n +2); do umount "$p" 2>/dev/null || true; done
wipefs -a "$dev" >>"$LOG_FILE"
printf 'label: gpt\nsize=%dGiB, type=U, name=DONKEYBOX\n' "$STICK_GIB" | sfdisk --wipe always "$dev" >>"$LOG_FILE"
partprobe "$dev"; udevadm settle
part=$(lsblk -lnpo NAME "$dev" | sed -n 2p)
mkfs.vfat -F 32 -n DONKEYBOX "$part" >>"$LOG_FILE"
mnt=$(mktemp -d); src=$(mktemp -d)
mount "$part" "$mnt"; mount -o loop,ro "$iso" "$src"
big=$(find "$src" -type f -size +4095M | head -1)
[[ -z $big ]] || die "File over 4 GB in the ISO ($big); FAT32 can't hold it."
run_metered "Copy Ubuntu to the stick" "$(du -sb "$src" | cut -f1)" "du -sb '$mnt' | cut -f1" -- \
  cp -rT "$src" "$mnt"
umount "$src"; rmdir "$src"

# ---- the kit, the ROM, your extras ----
mkdir -p "$mnt/donkeybox/roms"
tar -C "$REPO" --exclude=.git --exclude=private --exclude=roms --exclude=art --exclude=sounds --exclude=dist -cf - . |
  tar -C "$mnt/donkeybox" --no-same-owner -xf -
cp "$ROM" "$mnt/donkeybox/roms/dkong.zip"
# Cloning from a DonkeyBox stick or laptop: bring its own art/sounds along.
for d in art sounds; do [[ -d $REPO/$d ]] && cp -r "$REPO/$d" "$mnt/donkeybox/"; done
if [[ -f $ROMDIR/ape.txt ]]; then mkdir -p "$mnt/donkeybox/art"; cp "$ROMDIR/ape.txt" "$mnt/donkeybox/art/"; ok "Your banner art is on board"; fi
for w in phase "done" fail; do
  [[ -f $ROMDIR/$w.wav ]] && { mkdir -p "$mnt/donkeybox/sounds"; cp "$ROMDIR/$w.wav" "$mnt/donkeybox/sounds/"; ok "Your $w.wav is on board"; }
done
[[ -f $REPO/../donkeybox.conf ]] && cp "$REPO/../donkeybox.conf" "$mnt/donkeybox.conf"   # a clone keeps your settings
run_metered "Flush to the stick" 0 "echo 0" -- sync
umount "$mnt"; rmdir "$mnt"
play "done"
ok "Stick ready. Boot the target laptop from it (F12 on a ThinkPad), then:  sudo /cdrom/donkeybox/scripts/donkeybox.sh"
