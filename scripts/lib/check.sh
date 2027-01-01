# shellcheck shell=bash
# donkeybox --check: is this laptop (and the stick in it) ready for DonkeyBox? One line per item, PASS / WARN / FAIL,
# and nothing is changed: no mount, no write, no network, no question. Exit 1 if anything FAILs.
# Uses donkeybox.sh's own helpers (secure_boot_on, boot_dev, disk_guess, dbx_disks, disk_desc), so it judges the way
# the install does. Paths a test points elsewhere: CHECK_CPUINFO, CHECK_EFI, CHECK_KVM, CHECK_TPM, MSDM_FW, PRIVATE.

CHECK_CPUINFO=${CHECK_CPUINFO:-/proc/cpuinfo}
CHECK_EFI=${CHECK_EFI:-/sys/firmware/efi}
CHECK_KVM=${CHECK_KVM:-/dev/kvm}
CHECK_TPM=${CHECK_TPM:-/dev/tpmrm0}
_chk_n=(0 0 0)   # pass warn fail
chk() { # chk pass|warn|fail "Item" "what it means"
  local i tag col
  case $1 in pass) i=0 tag=PASS col=$C_G ;; warn) i=1 tag=WARN col=$C_Y ;; *) i=2 tag=FAIL col=$C_R ;; esac
  _chk_n[i]=$((_chk_n[i] + 1))
  printf '  %s%-4s%s  %-22s %s\n' "$col" "$tag" "$C_0" "$2" "$3"
}

chk_clock() { # chk_clock NOW_EPOCH STICK_EPOCH: a wrong clock breaks the apt signature check and TLS
  local now=$1 built=$2
  if (( now < built - 86400 )); then chk fail "Clock" "$(date -d "@$now" '+%F %R') is before this stick was built ($(date -d "@$built" +%F)): set the date in the BIOS"
  elif (( now > built + 2 * 365 * 86400 )); then chk warn "Clock" "$(date -d "@$now" +%F) is over 2 years after this stick was built: right date? (a stale stick's keys may have expired)"
  else chk pass "Clock" "$(date -d "@$now" '+%F %R %Z')"; fi
}

chk_disk() { # the disk the install would pick, by the same rules (biggest fixed internal disk, not the stick)
  local d size ser
  d=$(disk_guess "$(boot_dev)")
  if [[ -z $d ]]; then chk fail "Install disk" "no fixed internal disk found (USB disks are never guessed)"; return; fi
  size=$(lsblk -bdno SIZE "$d" 2>/dev/null || echo 0)
  if (( size < MIN_DISK_GIB * 1024**3 )); then chk fail "Install disk" "$(disk_desc "$d"): under MIN_DISK_GIB=$MIN_DISK_GIB"
  else chk pass "Install disk" "$(disk_desc "$d") (the install asks before it erases anything)"; fi
  ser=$(lsblk -dno SERIAL "$d" 2>/dev/null | tr -d ' ')
  if [[ -z ${TARGET_SERIAL:-} ]]; then chk warn "Disk pin" "TARGET_SERIAL is not set: set TARGET_SERIAL=$ser in donkeybox.conf to refuse every other disk"
  elif [[ $ser == "$TARGET_SERIAL" ]]; then chk pass "Disk pin" "serial $ser matches TARGET_SERIAL"
  else chk fail "Disk pin" "the guessed disk's serial is '${ser:-none}', not TARGET_SERIAL=$TARGET_SERIAL"; fi
  local others; others=$(dbx_disks | grep -vx "$d" || true)
  if [[ -n $others ]]; then chk warn "Other DonkeyBox disks" "$(paste -sd' ' <<<"$others") carry DonkeyBox partitions: unplug them before you install"
  else chk pass "Other DonkeyBox disks" "none plugged in"; fi
}

chk_msdm() { # the firmware's Windows key table, and the stick's copy of it (compared, never shown)
  if [[ ! -r $MSDM_FW ]]; then chk warn "Windows key (MSDM)" "no key table in this firmware: Windows will ask for activation"; return; fi
  if [[ ! -f $PRIVATE/msdm.bin ]]; then chk pass "Windows key (MSDM)" "in the firmware (no copy on the stick to compare)"
  elif cmp -s "$MSDM_FW" "$PRIVATE/msdm.bin"; then chk pass "Windows key (MSDM)" "in the firmware, and the stick's copy MATCHES"
  else chk fail "Windows key (MSDM)" "the stick's msdm.bin is another machine's key table (the install would ask which to use)"; fi
}

chk_secureboot() { # installed DonkeyBox: what donkeybox-secureboot status says, one line per item
  local k v sb=off
  while read -r k v; do
    case $k:$v in
      secureboot:on) sb=on; chk pass "Secure Boot" "on" ;;
      secureboot:off) chk pass "Secure Boot" "off (can go on: DonkeyBox's key and signatures are ready, see below)" ;;
      refind:signed) chk pass "rEFInd signed" "with this laptop's own key, behind Ubuntu's shim" ;;
      refind:unsigned) if [[ $sb == on ]]; then chk fail "rEFInd signed" "no: run sudo donkeybox-secureboot sign (Ubuntu still starts from the F12 menu)"
                       else chk warn "rEFInd signed" "no: run sudo donkeybox-secureboot sign before turning Secure Boot on"; fi ;;
      key:enrolled) chk pass "Secure Boot key" "enrolled (shim trusts rEFInd)" ;;
      key:pending) chk warn "Secure Boot key" "queued: confirm it on the blue screen at the next restart (password ${SB_MOK_PASSWORD:-donkeybox})" ;;
      key:no) if [[ $sb == on ]]; then chk fail "Secure Boot key" "not enrolled: run sudo donkeybox-secureboot enroll and restart"
              else chk warn "Secure Boot key" "not enrolled yet: sudo donkeybox-secureboot enroll, then restart (before Secure Boot goes on)"; fi ;;
      tpm-*:matches) chk pass "TPM unlock (${k#tpm-})" "sealed to this start (PCR 7)" ;;
      tpm-*:reseal) chk warn "TPM unlock (${k#tpm-})" "PCR 7 changed: restart Ubuntu and type the boot PIN when asked (or sudo donkeybox-secureboot reseal)" ;;
    esac
  done < <("${CHECK_SB_TOOL:-/usr/local/sbin/donkeybox-secureboot}" status 2>/dev/null)
}

dbx_check() {
  local stick_built; stick_built=$(stat -c %Y "$REPO/VERSION" 2>/dev/null || date +%s)
  printf '\nDonkeyBox %s check: %s %s (nothing is changed)\n\n' "$VERSION" \
    "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)" "$(cat /sys/class/dmi/id/product_version 2>/dev/null)"
  if [[ -d $CHECK_EFI ]]; then chk pass "UEFI boot" "yes"; else chk fail "UEFI boot" "started in legacy BIOS mode: DonkeyBox needs UEFI"; fi
  if ! grep -qE '\b(svm|vmx)\b' "$CHECK_CPUINFO"; then chk fail "Virtualization" "the CPU shows no SVM/VT-x: the VMs can't run"
  elif [[ -e $CHECK_KVM ]]; then chk pass "Virtualization" "on ($CHECK_KVM)"
  else chk fail "Virtualization" "off in the BIOS (no $CHECK_KVM): F1 on a ThinkPad, turn on AMD-V/SVM"; fi
  if [[ -x ${CHECK_SB_TOOL:-/usr/local/sbin/donkeybox-secureboot} ]]; then chk_secureboot   # an installed DonkeyBox
  elif secure_boot_on; then chk fail "Secure Boot" "ON: install with it OFF (F1, Security, Secure Boot). DonkeyBox signs everything; turn it back on afterwards"
  else chk pass "Secure Boot" "off (right for the install; it can go on afterwards)"; fi
  if [[ -e $CHECK_TPM ]]; then chk pass "TPM 2.0" "yes: VM drives unlock with the TPM$([[ ${VM_PIN:-yes} == yes ]] && echo ' + your boot PIN')"
  else chk warn "TPM 2.0" "none: every Windows/macOS boot asks the VM drive's recovery passphrase (and no boot PIN)"; fi
  if (( RAM_GIB >= 31 )); then chk pass "RAM" "$RAM_GIB GiB"
  elif (( RAM_GIB >= 15 )); then chk warn "RAM" "$RAM_GIB GiB: Windows and macOS together want 32 GiB"
  else chk fail "RAM" "$RAM_GIB GiB: the VMs want 16 GiB at the very least"; fi
  if (( THREADS >= 8 )); then chk pass "CPU threads" "$THREADS"; else chk warn "CPU threads" "$THREADS: the VMs will be slow"; fi
  chk_clock "$(date +%s)" "$stick_built"
  chk_disk
  chk_msdm
  if [[ -n $(blkid -L DBXPAYLOAD 2>/dev/null) ]]; then chk pass "Stick payload" "found: offline install (every file is checksummed before the wipe)"
  else chk warn "Stick payload" "no DBXPAYLOAD partition: an online install (needs Wi-Fi or a cable)"; fi
  if [[ ${BIGSAD:-no} == yes ]]; then chk pass "Game ROM" "bigsad: Pac-Man, or a frown"
  elif compgen -G "$REPO/roms/dkong.zip" >/dev/null || compgen -G "/cdrom/donkeybox/roms/dkong.zip" >/dev/null; then chk pass "Game ROM" "dkong.zip found"
  else chk fail "Game ROM" "no dkong.zip in donkeybox/roms/ on the stick: no Donkey Kong, no DonkeyBox"; fi
  printf '\n%d passed, %d warnings, %d failed\n' "${_chk_n[0]}" "${_chk_n[1]}" "${_chk_n[2]}"
  (( _chk_n[2] == 0 ))
}
