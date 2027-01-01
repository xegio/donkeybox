#!/usr/bin/env bash
# Secure Boot practice rig, inside the VM (run by run-rig.sh over SSH, as root). Runs DonkeyBox's OWN step functions
# (scripts/donkeybox.sh in library mode), not copies of them, in practice mode with the tiny stand-in guests.
#
#   guest-stage.sh install    the installed-Ubuntu steps: Windows + macOS volumes and stand-in installs, launcher,
#                             boot menu, boot picker, Secure Boot signing (+ key queued), desktop icons
#   guest-stage.sh update-launcher   donkeybox --update-launcher (a fresh launcher into the spare slot)
#   guest-stage.sh status     donkeybox-secureboot status + the launcher logs on both VM volumes
#   guest-stage.sh olddrive [DEV]  a small fake old Windows drive (NTFS) on the blank 1 GiB disk, with a test copy plan
set -uo pipefail
export DONKEYBOX_LIB=1 TEST_MODE=yes TEST_GUESTS=fake TEST_PASSWORD=${TEST_PASSWORD:-Rig2026pin} WINDOW=no
export ENABLE_WINDOWS=yes ENABLE_MACOS=yes ENABLE_AI=no ENABLE_CLAUDE=no SB_MOK=yes SUDO_USER=beast
export WIN_MEM=1G MAC_MEM=1G WIN_VCPUS=2 MAC_VCPUS=2

stage_install() {
  # shellcheck source=../../scripts/donkeybox.sh
  source /opt/donkeybox/scripts/donkeybox.sh || { echo "couldn't load donkeybox.sh"; exit 1; }
  set +e; trap - ERR   # the rig reports each step itself
  # shellcheck disable=SC2034  # read by donkeybox.sh
  DBX_DISK=/dev/vda LIVE_USER=beast STATE=/var/lib/donkeybox/state LOG_FILE=/var/log/donkeybox.log
  mkdir -p /var/lib/donkeybox /etc/donkeybox; touch "$STATE"
  mountpoint -q /boot/efi || mount /boot/efi
  local step fn rc all=0
  # shellcheck disable=SC2034  # read by p_pool and p_shared
  SZ_WIN=3 SZ_MAC=9 SZ_SHARED=1   # the rig's pool partition (build-rig.sh)
  local pre=(); [[ -e $(bylabel donkeybox-pool) ]] && pre=("pool:p_pool" "shared:p_shared")
  for step in "${pre[@]}" "win_prep:p_win_prep" "win_install:p_win_install" "mac_prep:p_mac_prep" "mac_install:p_mac_install" \
              "launcher:p_launcher" "bootmenu:p_bootmenu" "bootpicker:p_bootpicker" "secureboot:p_secureboot" \
              "icons:ssd_copy_shortcut"; do
    fn=${step#*:}; step=${step%%:*}
    done_phase "$step" && { echo "RIG-STEP $step already done"; continue; }
    # RIG_SKIP_GUESTS=yes: no stand-in guest installs. Inside this VM they are a VM in a VM (Beast, Jan 1: nothing
    # nested; the guests' own runs are tested as standalone VMs), and under TCG twice over they take hours.
    if [[ ${RIG_SKIP_GUESTS:-} == yes && $step == @(win_install|mac_install) ]]; then
      mark "$step"; echo "RIG-STEP $step SKIPPED (nested stand-in guest)"; continue
    fi
    echo "RIG-STEP $step start $(date +%T)"
    ( set -e; "$fn" ); rc=$?
    if ((rc == 0)); then mark "$step"; echo "RIG-STEP $step PASS $(date +%T)"; else echo "RIG-STEP $step FAIL rc=$rc $(date +%T)"; all=1; break; fi
  done
  return $all
}

stage_status() {
  /usr/local/sbin/donkeybox-secureboot status
  echo "--- mokutil --sb-state: $(mokutil --sb-state 2>&1)"
  echo "--- PCR 7: $(cat /sys/class/tpm/tpm0/pcr-sha256/7 2>/dev/null)"
  local v
  for v in win mac; do
    mountpoint -q "/var/lib/donkeybox/$v" || mount "/var/lib/donkeybox/$v" 2>/dev/null
    echo "--- $v launcher.log:"; tail -n 5 "/var/lib/donkeybox/$v/launcher.log" 2>/dev/null || echo "(none)"
  done
  echo "--- secureboot log:"; tail -n 15 /var/log/donkeybox-secureboot.log 2>/dev/null
  echo "--- news:"; cat /var/lib/donkeybox/secureboot/news.txt 2>/dev/null
}

stage_olddrive() {
  # The blank 1 GiB disk (QEMU rig: /dev/vdb; Gamma, test-vm.ps1 -SecureBootTest: a SATA disk), or the one named.
  local d=${1:-} m=/mnt/rig-old
  [[ -n $d ]] || d=$(lsblk -dbnpo NAME,SIZE,TYPE | awk '$2 == 1073741824 && $3 == "disk" {print $1; exit}')
  [[ -b $d ]] || { echo "no blank 1 GiB disk for the fake old drive"; return 1; }
  if [[ $(blkid -s TYPE -o value "${d}1" 2>/dev/null) != ntfs ]]; then
    printf 'label: gpt\n,,EBD0A0A2-B9E5-4433-87C0-68B6B72699C7\n' | sfdisk -q "$d"; udevadm settle
    mkfs.ntfs -Q -q -L OLDWIN "${d}1"
  fi
  mkdir -p "$m"; mount -t ntfs-3g "${d}1" "$m"
  local u=$m/Users/you c=$m/Users/you/Downloads/claude_work   # the example plan's names
  mkdir -p "$c/ssd_copy" "$c/Documents/Taxes" "$c/Photos/2025" "$u/.ssh" "$u/Desktop"
  echo "a test document" >"$c/Documents/notes.txt"; head -c 1M /dev/urandom >"$c/Documents/Taxes/2025.pdf"
  head -c 3M /dev/urandom >"$c/Photos/2025/photo1.jpg"; echo "not a real key" >"$u/.ssh/id_test"
  echo "shortcut" >"$u/Desktop/readme.txt"
  cp /opt/donkeybox/scripts/ssd-copy/copy-plan.example.json "$c/ssd_copy/copy-plan.json"
  sync; umount "$m"; echo "fake old drive ready on ${d}1"
}

case ${1:-} in
  install) shopt -s extglob; stage_install ;;
  update-launcher) DONKEYBOX_LIB="" bash /opt/donkeybox/scripts/donkeybox.sh --update-launcher ;;
  status) stage_status ;;
  olddrive) stage_olddrive "${2:-}" ;;
  *) echo "usage: $0 install|status|olddrive"; exit 2 ;;
esac
