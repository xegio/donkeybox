#!/usr/bin/env bash
# DonkeyBox stick maker for Linux: the same job as windows/donkeybox.ps1, from any Ubuntu/Debian machine,
# including a finished DonkeyBox laptop (to make your next one) or the DonkeyBox live session itself.
#
#   One-liner:   curl -fsSL https://raw.githubusercontent.com/xegio/donkeybox/main/install.sh | bash
#   From a kit:  sudo ./scripts/make-stick.sh [options] [path/to/dkong.zip]
#
# Ready-to-go stick, three partitions:
#   1  DONKEYBOX   FAT32 8 GB: Ubuntu live + kit + cloud-init seed (DonkeyBox starts by itself), no persistence
#   2  DBXMACINST  exFAT, MACINST_GIB (24): the macOS FULL installer + install.sh; the Mac VM reads it straight from the
#                  stick, read-only (no 17 GB copy, and nothing else of the stick is visible to the Mac)
#   3  DBXPAYLOAD  exFAT, the rest: every download the install needs + SHA256SUMS (tools/payload.py)
# Options:
#   --live-only      rebuild only partition 1, from the payload's Ubuntu ISO (no download, partition 2 untouched)
#   --refresh        partition 2: fetch only what changed or is missing, rewrite SHA256SUMS
#   --no-fetch       never download; list what is missing
#   --from DIR       folder with local copies to reuse (repeatable)
#   --disk DEV       the stick (no question)      --yes   no questions      --ai   include the AI stack
#   --no-verify      don't read the stick back after writing the payload (it is, by default)
# msdm.bin (private/) survives every rebuild and is checked by SHA256 (MATCH / MISMATCH only).
# STATUS: 0.4.0-alpha, UNTESTED on real sticks.
set -Eeuo pipefail
SELF=$(readlink -f "${BASH_SOURCE[0]}")
REPO=$(dirname "$(dirname "$SELF")")
export LOG_FILE=/tmp/donkeybox-stick.log
# shellcheck source=lib/ui.sh
source "$REPO/scripts/lib/ui.sh"
trap 'die "line $LINENO: $BASH_COMMAND"' ERR
[[ $EUID -eq 0 ]] || exec sudo -E "$SELF" "$@"
touch "$LOG_FILE"

WORK=${DONKEYBOX_WORK:-/var/cache/donkeybox}      # internal disk, never the stick
LIVE_GIB=8
MODE=build FETCH=yes YES=no AI=no VERIFY=yes dev="" ROM=""; FROM=("$WORK")
while (($#)); do
  case $1 in
    --live-only) MODE=live ;; --refresh) MODE=refresh ;; --no-fetch) FETCH=no ;; --yes) YES=yes ;; --ai) AI=yes ;;
    --no-verify) VERIFY=no ;; --from) FROM+=("$2"); shift ;; --disk) dev=$2; shift ;;
    -*) die "Unknown option $1" ;; *) ROM=$1 ;;
  esac; shift
done
mkdir -p "$WORK"
banner "DonkeyBox $(cat "$REPO/VERSION") - ready-to-go stick (Linux): $MODE"

# ---- Donkey Kong is mandatory ----
if [[ -z $ROM && -f $REPO/roms/dkong.zip ]]; then ROM=$REPO/roms/dkong.zip; info "Using the ROM from this kit"; fi
if [[ -z $ROM && -f $WORK/dkong.zip ]]; then ROM=$WORK/dkong.zip; fi
if [[ -z $ROM && $YES != yes ]] && command -v zenity >/dev/null && [[ -n ${SUDO_USER:-} ]]; then
  ROM=$(sudo -u "$SUDO_USER" env DISPLAY="${DISPLAY:-:0}" zenity --file-selection \
        --title='DonkeyBox: pick your Donkey Kong ROM (dkong.zip). Mandatory.' --file-filter='*.zip' 2>/dev/null || true)
fi
[[ -z $ROM && $YES != yes ]] && read -r -p "Path to your dkong.zip: " ROM
[[ -f $ROM ]] || die "No ROM, no DonkeyBox. How to get one: https://github.com/xegio/donkeybox#getting-a-rom"
(( $(python3 -I -c 'import sys,zipfile;print(len(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ROM" 2>/dev/null || echo 0) >= 5 )) \
  || die "$ROM doesn't look like a Donkey Kong ROM set. No ROM, no DonkeyBox."
ROMDIR=$(dirname "$(readlink -f "$ROM")")
cp -f "$ROM" "$WORK/dkong.zip" 2>/dev/null || true
ok "ROM: $ROM"

# ---- pick the stick ----
# The default is a USB disk that already is a DonkeyBox stick, or the only USB disk there is. With more than one and
# none labelled DONKEYBOX there is no default: a USB backup drive is a USB disk too (review M3).
stick_guess() { # stick_guess BOOTDISK
  local d usb=()
  while read -r d; do [[ -n $d && $d != "/dev/$1" ]] && usb+=("$d"); done < <(lsblk -dpno NAME,TRAN | awk '$2=="usb"{print $1}')
  for d in "${usb[@]}"; do grep -qx DONKEYBOX <<<"$(lsblk -lno LABEL "$d" 2>/dev/null)" && { echo "$d"; return 0; }; done
  ((${#usb[@]} == 1)) && echo "${usb[0]}"
  return 0
}
bootdisk=$(lsblk -no PKNAME "$(findmnt -no SOURCE /cdrom 2>/dev/null || findmnt -no SOURCE /)" 2>/dev/null | head -1 || true)
if [[ -z $dev ]]; then
  info "USB disks:"; lsblk -dpno NAME,SIZE,MODEL,TRAN | awk '$NF=="usb"' | sed 's/^/    /'
  guess=$(stick_guess "$bootdisk")
  read -r -p "Stick [${guess:-type it}]: " dev; dev=${dev:-$guess}
  [[ -n $dev ]] || die "More than one USB disk and none is a DonkeyBox stick: type the stick's name (or use --disk). Nothing changed."
fi
[[ -b $dev ]] || die "$dev is not a disk"
[[ $(lsblk -dno TRAN "$dev") == usb || $(lsblk -dno TYPE "$dev") == loop ]] || die "$dev is not a USB disk. Refusing."
[[ $(basename "$dev") != "$bootdisk" ]] || die "$dev is the disk this system is running from. Plug in a second stick."
partof() { lsblk -lnpo NAME,LABEL "$dev" | awk -v l="$1" '$2==l{print $1}' | head -1; }
case $MODE in
  build)   ask_what="This ERASES $dev ($(lsblk -dno MODEL "$dev"), $(lsblk -dno SIZE "$dev"))." ;;
  live)    ask_what="This rebuilds ONLY the live partition on $dev (the payload partition is not touched)." ;;
  refresh) ask_what="" ;;
esac
[[ -z $ask_what || $YES == yes ]] || ask_exact "$ask_what" ERASE || die "Stopped. Nothing changed."
for p in $(lsblk -lnpo NAME "$dev" | tail -n +2); do umount "$p" 2>/dev/null || true; done

# ---- msdm.bin + the stick's settings survive the rebuild ----
# The kept copy lives OFF the stick, in a dated folder that is never deleted: a rebuild that stops halfway (after the
# wipe) used to take the only msdm.bin with it, because the keep folder was a temp dir (review H1). The next rebuild
# finds the newest earlier copy when the stick has none any more.
KEEP_ROOT=${DONKEYBOX_KEEP_ROOT:-/var/lib/donkeybox/stick-keep}
mkdir -p "$KEEP_ROOT"; chmod 700 "$KEEP_ROOT"
KEEP=$KEEP_ROOT/$(date +%Y%m%d-%H%M%S)-$$; mkdir -p "$KEEP"; chmod 700 "$KEEP"; M1=$(mktemp -d); M2=$(mktemp -d)
cleanup() { umount "$M1" "$M2" ${M3:+"$M3"} 2>/dev/null || true; rmdir "$KEEP" 2>/dev/null || true; rmdir "$M1" "$M2" 2>/dev/null || true; }
trap cleanup EXIT
# A conf written by test-vm.ps1 (TEST_MODE, a test password, small VMs) and its SSH key are for practice runs only:
# they are not carried into a rebuilt stick (review H3). test-vm.ps1 writes them again for the next practice run.
# Any TEST_ setting counts (TEST_MODE, TEST_GUESTS=fake for the stand-in guests, TEST_PASSWORD...), not just TEST_MODE=yes.
is_test_conf() { grep -q 'Written by test-vm.ps1' <<<"$(head -n 5 "$1")" || grep -qE '^[[:space:]]*(export[[:space:]]+)?TEST_[A-Z_]*=' "$1"; }
# A real stick never carries practice settings: checked on the finished stick, just before "Stick ready" (Beast, Dec 31:
# no stand-in guests on the real install). A stray SSH test key is removed; a conf with TEST_ lines stops the build.
real_stick_guard() { # real_stick_guard STICK_ROOT
  local f bad=""
  [[ -f $1/donkeybox-test.pub ]] && { rm -f "$1/donkeybox-test.pub"; warn "Removed donkeybox-test.pub from the stick (practice runs only)"; }
  for f in "$1/donkeybox.conf" "$1/donkeybox/donkeybox.conf"; do
    [[ -f $f ]] && is_test_conf "$f" && bad+=" ${f#"$1"/}"
  done
  [[ -z $bad ]] || die "Practice-run settings (TEST_ lines: test mode, stand-in guests, test password) are on the stick in:$bad. A real stick must not have them. Remove those lines and build again."
}
keep() {
  local p d f; for p in "$(partof DONKEYBOX)" "$(partof DBXPAYLOAD)"; do
    [[ -n $p ]] || continue; mount -o ro "$p" "$M1" 2>/dev/null || continue
    for d in "$M1/donkeybox/private" "$M1/private"; do [[ -f $d/msdm.bin && ! -f $KEEP/private/msdm.bin ]] && { mkdir -p "$KEEP/private"; cp -R "$d/." "$KEEP/private/"; }; done
    if [[ -f $M1/donkeybox.conf ]] && is_test_conf "$M1/donkeybox.conf"; then
      warn "Left out the practice-run settings (donkeybox.conf written by test-vm.ps1, and donkeybox-test.pub): not for a real install"
    else
      for f in donkeybox.conf donkeybox-test.pub; do [[ -f $M1/$f ]] && cp "$M1/$f" "$KEEP/"; done
    fi
    umount "$M1"
  done
  if [[ ! -f $KEEP/private/msdm.bin ]]; then   # the stick has none (an earlier rebuild stopped halfway): the newest kept one
    f=$(find "$KEEP_ROOT" -mindepth 3 -maxdepth 3 -path '*/private/msdm.bin' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
    [[ -n $f ]] && { mkdir -p "$KEEP/private"; cp -R "$(dirname "$f")/." "$KEEP/private/"; warn "The stick had no msdm.bin: using the copy kept at $(dirname "$(dirname "$f")")"; }
  fi
  sync
  [[ -n $(ls -A "$KEEP") ]] && ok "Kept msdm.bin / settings from the stick in $KEEP (off the stick, kept after the rebuild too)"; return 0
}

# ---- partitions ----
if [[ $MODE == build ]]; then
  keep
  wipefs -a "$dev" >>"$LOG_FILE"
  printf 'label: gpt\nsize=%dGiB, type=U, name=DONKEYBOX\nsize=%dGiB, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name=DBXMACINST\ntype=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name=DBXPAYLOAD\n' "$LIVE_GIB" "${MACINST_GIB:-24}" |
    sfdisk --wipe always "$dev" >>"$LOG_FILE"
  partprobe "$dev"; udevadm settle
  P1=$(lsblk -lnpo NAME "$dev" | sed -n 2p); P3=$(lsblk -lnpo NAME "$dev" | sed -n 3p); P2=$(lsblk -lnpo NAME "$dev" | sed -n 4p)
  mkfs.vfat -F 32 -n DONKEYBOX "$P1" >>"$LOG_FILE"; mkfs.exfat -L DBXMACINST "$P3" >>"$LOG_FILE"; mkfs.exfat -L DBXPAYLOAD "$P2" >>"$LOG_FILE"
  udevadm settle
else
  P1=$(partof DONKEYBOX); P2=$(partof DBXPAYLOAD); P3=$(partof DBXMACINST)   # older sticks: no DBXMACINST
  [[ -n $P2 ]] || die "No DBXPAYLOAD partition on $dev: build the stick first."
  if [[ $MODE == live ]]; then [[ -n $P1 ]] || die "No DONKEYBOX partition on $dev."; keep; mkfs.vfat -F 32 -n DONKEYBOX "$P1" >>"$LOG_FILE"; fi
fi
mount "$P2" "$M2"

# ---- payload ----
if [[ $MODE != live ]]; then
  args=("$([[ $MODE == refresh ]] && echo refresh || echo build)" "$M2"); for d in "${FROM[@]}"; do [[ -d $d ]] && args+=(--from "$d"); done
  [[ $FETCH == no ]] && args+=(--no-fetch); [[ $AI == yes ]] && args+=(--ai)
  if [[ -n ${P3:-} ]]; then   # the Mac VM's partition: install.sh first, so its SHA256SUMS covers it
    M3=$(mktemp -d); mount "$P3" "$M3"; install -m 755 "$REPO/scripts/macos/install.sh" "$M3/install.sh"; args+=(--macinst "$M3")
  fi
  rc=0; python3 -I -u "$REPO/tools/payload.py" "${args[@]}" | while IFS= read -r l; do
    case $l in PROGRESS*) set -- $l; printf '\r  %s %3s%%  %s / %s   ' "${*:5}" "$2" "$(human "$3")" "$(human "$4")" ;;
               *) printf '\n'; info "$l" ;; esac; done || rc=$?
  echo
  [[ -n ${M3:-} ]] && { umount "$M3"; rmdir "$M3"; }
  (( rc == 0 || rc == 2 )) || die "payload.py failed (exit $rc)"
  (( rc == 2 )) && warn "Payload incomplete (MISSING lines above): the install refuses to start until they're there (--refresh)."
  # Read the stick back (review M11), past the page cache: a bad or fake-capacity stick shows up now, not on install day.
  if [[ $VERIFY == yes ]]; then
    info "Reading the stick back against its SHA256SUMS (--no-verify skips this)"
    sync; echo 3 >/proc/sys/vm/drop_caches
    roots=("$M2"); [[ -n ${P3:-} ]] && { M3=$(mktemp -d); mount -o ro "$P3" "$M3"; roots+=("$M3"); }
    vrc=0; for r in "${roots[@]}"; do
      python3 -I -u "$REPO/tools/payload.py" verify "$r" | while IFS= read -r l; do
        case $l in PROGRESS*) set -- $l; printf '\r  %s %3s%%  %s / %s   ' "${*:5}" "$2" "$(human "$3")" "$(human "$4")" ;;
                   *) printf '\n'; info "$l" ;; esac; done || vrc=1
    done; echo
    [[ -n ${M3:-} ]] && { umount "$M3"; rmdir "$M3"; }
    (( vrc == 0 )) || die "The stick doesn't read back what was written (FAIL lines above). Try another stick, or run again."
  fi
fi

# ---- live partition ----
restore_msdm() {
  local ref=""; [[ -f $KEEP/private/msdm.bin ]] && ref=$KEEP/private/msdm.bin
  [[ -z $ref && -f $M1/donkeybox/private/msdm.bin ]] && ref=$M1/donkeybox/private/msdm.bin
  [[ -n $ref ]] || { warn "No msdm.bin to keep (the live session saves the firmware's copy on first boot)."; return 0; }
  mkdir -p "$M1/donkeybox/private"; [[ $ref == "$M1"/* ]] || cp -R "$KEEP/private/." "$M1/donkeybox/private/"
  if [[ $MODE != live ]]; then mkdir -p "$M2/private"; cp "$M1/donkeybox/private/msdm.bin" "$M2/private/msdm.bin"; fi
  local a b; a=$(sha256sum <"$M1/donkeybox/private/msdm.bin"); b=$(sha256sum <"$ref")
  [[ $a == "$b" ]] && ok "msdm.bin on the stick vs the kept copy: SHA256 MATCH" || die "msdm.bin: SHA256 MISMATCH after the rebuild"
}
mount "$P1" "$M1"
if [[ $MODE != refresh ]]; then
  iso=$(ls "$M2"/ubuntu/ubuntu-24.04*-desktop-amd64.iso 2>/dev/null | sort -V | tail -1 || true)
  [[ -n $iso ]] || die "No Ubuntu ISO on the payload ($M2/ubuntu): run without --live-only first."
  sum=$(grep -F "ubuntu/$(basename "$iso")" "$M2/SHA256SUMS" | cut -d' ' -f1 || true)
  if [[ -n $sum ]]; then
    run_metered "Check the Ubuntu ISO (SHA256)" "$(stat -c %s "$iso")" "awk '/^rchar/{print \$2}' /proc/\$(pgrep -n -x sha256sum)/io" -- \
      bash -c "echo '$sum  $iso' | sha256sum -c --quiet"
    ok "Ubuntu ISO: SHA256 MATCH"
  fi
  src=$(mktemp -d); mount -o loop,ro "$iso" "$src"
  big=$(find "$src" -type f -size +4095M | head -1)
  [[ -z $big ]] || die "File over 4 GB in the ISO ($big); FAT32 can't hold it."
  # Files only: FAT32 can't hold the ISO's symlinks (ubuntu -> ., dists/stable and dists/unstable -> noble), and plain
  # cp -r stops on them. Nothing boots through them; the Windows builder never sees them either.
  run_metered "Live partition (Ubuntu)" "$(du -sb "$src" | cut -f1)" "du -sb '$M1' | cut -f1" -- \
    bash -c 'cd "$1" && find . -type f -print0 | xargs -0 cp --parents -t "$2"' _ "$src" "$M1"
  umount "$src"; rmdir "$src"
  for c in "$M1/boot/grub/grub.cfg" "$M1/boot/grub/loopback.cfg"; do
    [[ -f $c ]] && ! grep -q ds=nocloud "$c" &&
      sed -i -E "s|^(\s*linux\s+/casper/\S+)(.*)(\s---)|\1\2 nopersistent 'ds=nocloud;s=file:///cdrom/nocloud/'\3|" "$c"
  done
  ok "Boot menu: DonkeyBox starts by itself (cloud-init seed), no persistence partition"
  mkdir -p "$M1/donkeybox/roms"
  tar -C "$REPO" --exclude=.git --exclude=private --exclude=roms --exclude=art --exclude=sounds --exclude=dist -cf - . |
    tar -C "$M1/donkeybox" --no-same-owner -xf -
  cp -R "$REPO/stick/nocloud" "$M1/nocloud"
  cp "$ROM" "$M1/donkeybox/roms/dkong.zip"
  # bigsad's Pac-Man (optional, yours): pacman.zip, and puckman.zip for a split set, from next to dkong.zip or the kit
  for z in pacman puckman; do
    for d in "$ROMDIR" "$REPO/roms"; do [[ -f $d/$z.zip ]] && { cp "$d/$z.zip" "$M1/donkeybox/roms/"; ok "Your $z.zip is on board (bigsad)"; break; }; done
  done
  for d in art sounds; do [[ -d $REPO/$d ]] && cp -R "$REPO/$d" "$M1/donkeybox/"; done
  if [[ -f $ROMDIR/ape.txt ]]; then mkdir -p "$M1/donkeybox/art"; cp "$ROMDIR/ape.txt" "$M1/donkeybox/art/"; ok "Your banner art is on board"; fi
  for w in phase "done" fail; do
    [[ -f $ROMDIR/$w.wav ]] && { mkdir -p "$M1/donkeybox/sounds"; cp "$ROMDIR/$w.wav" "$M1/donkeybox/sounds/"; ok "Your $w.wav is on board"; }
  done
  for f in donkeybox.conf donkeybox-test.pub; do [[ -f $KEEP/$f ]] && cp "$KEEP/$f" "$M1/$f"; done
  [[ -f $REPO/../donkeybox.conf && ! -f $M1/donkeybox.conf ]] && grep -vE '^[[:space:]]*(export[[:space:]]+)?TEST_[A-Z_]*=' "$REPO/../donkeybox.conf" >"$M1/donkeybox.conf"   # a clone keeps your settings, never practice ones
fi
real_stick_guard "$M1"
restore_msdm
run_metered "Flush to the stick" 0 "echo 0" -- sync
play "done"
ok "Stick ready. Boot the target laptop from it (F12 on a ThinkPad): DonkeyBox starts by itself."
